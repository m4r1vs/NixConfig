/*
Notifications in the style of Material 3 Expressive, as the rofi views and
Waybar: cards in our background with a shadow, and colors of the wallpaper for
what stands out. Each app has a shape and a color behind its icon, out of which
the mascot climbs in our own notifications.

`dir` has the colors, every role of Material as `@primary-container`, and the
images that shapes.py draws. `scripts.material-theme` writes both for each
wallpaper and mode. Our fork of swaync (pkgs/swaynotificationcenter.nix) adds
`imagemask`, `wavyprogress`, the count, the button for Do Not Disturb, the
classes `app-<name>`, `shape-<n>` and `photo`, and for photos `--image-color`,
their main color, and `.image-backdrop`, the photo behind the
`.notification-foreground`.

What to know about GTK 4 here:
- `*` unsets everything, as swaync's own style is always loaded before this one.
- There is no `:is()`, `:has()`, `::before`, `clip-path`, `mask` or `max-width`.
- A shape is an image. Black "-symbolic" ones take the `color` of their node with
  `-gtk-recolor`, the others are drawn in their color already.
- Popups are cut off at the edge of their window, so shadows have to fit into the
  margin of the cards.
- The newest notification of a group is its last child.
- Critical groups have the class as well, so what is for a single notification
  has to use `.notification.critical`.
*/
{
  lib,
  dir,
  mode,
  hostname,
  mascot,
}: let
  # From the edge of the display to the cards. Twice the gap of a window, as edges
  # in the same place look odd
  edge = 16;
  # Left of them, for their shadow. Together with `edge` it sets their width
  side = 12;

  shadow = "0 1px 3px alpha(black, 0.36), 0 4px 10px alpha(black, 0.24)";
  # Overshoots, like the springs of Material
  spring = duration: strength: "${toString duration}ms cubic-bezier(0.34, ${toString strength}, 0.64, 1)";

  px = n: "${toString n}px";
  image = name: size: ''background: url("${dir}/${name}.svg") center / ${px size} ${px size} no-repeat;'';
  recolored = name: ''background-image: -gtk-recolor(url("${dir}/${name}-symbolic.svg"));'';
  # `selectors` as one, each with something behind it
  each = selectors: suffix: lib.concatMapStringsSep ", " (selector: selector + suffix) selectors;

  # As the fork names it
  appClass = name:
    ".app-"
    + lib.stringAsChars (char:
      if builtins.match "[a-z0-9]" char == null
      then "-"
      else char) (lib.toLower name);
  # What nixos-notify and hey-computer send, with the mascot as the icon
  mascots = [(appClass hostname) (appClass "Hey Computer")];

  # Their notifications look like the album: spotify_player and the desktop client
  players = map (name: ".notification-row.photo" + appClass name) ["spotify_player" "spotify"];
  # The color of the cover with another lightness, and not more chroma than this.
  # Without one, e.g. if the daemon is older than this file, that of the wallpaper
  cover = lightness: chroma: "oklch(from var(--image-color, @primary) ${lightness} min(c, ${chroma}) h)";
  album =
    if mode == "dark"
    then {
      card = cover "0.29" "0.065";
      text = cover "0.95" "0.03";
      dim = cover "0.86" "0.06";
      button = cover "0.42" "0.08";
      accent = cover "0.82" "0.12";
      onAccent = cover "0.25" "0.06";
    }
    else {
      card = cover "0.90" "0.06";
      text = cover "0.22" "0.05";
      dim = cover "0.36" "0.08";
      button = cover "0.80" "0.09";
      accent = cover "0.48" "0.14";
      onAccent = cover "0.98" "0.01";
    };

  buttons = [".notification-action button" ".hc-draft-action" ".inline-reply-button"];
  expanded = ".notification-group:not(.collapsed) .notification-row";
  stacked = ".collapsed .notification-row";
in
  # css
  ''
    @import url("${dir}/colors.css");

    * {
      all: unset;
      font-family: "SFProDisplay Nerd Font";
      font-feature-settings: "tnum";
      font-size: 14px;
      font-weight: 500;
    }

    /* --- Cards. Radii: 28 outside, 12 of padding, 16 inside --- */
    .notification-background {
      margin: 4px ${px edge} 12px ${px side};
    }
    .floating-notifications scrolledwindow {
      padding-top: ${px (edge - 4)};
    }
    .notification {
      --card: @surface;
      --on-card: @on-surface;
      --dim: @on-surface-variant;
      border-radius: 28px;
      background: var(--card);
      color: var(--on-card);
      box-shadow: ${shadow};
      transition: background-color 200ms ease, border-radius ${spring 300 1.3};
    }
    .notification.critical {
      --card: @error-container;
      --on-card: @on-error-container;
      --dim: alpha(@on-error-container, 0.8);
    }
    .notification-content {
      padding: 12px;
    }
    .text-box {
      margin: 0 8px;
    }

    /* --- Icon: on the shape of its app, and a photo is cut into it --- */
    imagemask {
      min-width: 64px;
      min-height: 64px;
      margin-right: 6px;
      background: transparent center / 64px 64px no-repeat;
      color: @primary-fixed-dim;
    }
    .image-mask {
      background: transparent center / contain no-repeat;
      color: black;
    }
    .image {
      -gtk-icon-size: 40px;
      color: @on-secondary-fixed;
    }
    .photo .image {
      -gtk-icon-size: 64px;
    }
    .app-icon {
      margin: 0 3px -3px 0;
      padding: 3px;
      border-radius: 13px;
      background: var(--card);
      -gtk-icon-size: 20px;
    }
    ${lib.concatMapStrings (n: ''
      .shape-${toString n} imagemask, .shape-${toString n} .image-mask {
        ${recolored "app-${toString n}"}
      }
    '') (lib.range 0 7)}
    /* Both colors of the wallpaper take turns */
    ${each [".shape-0" ".shape-2" ".shape-4" ".shape-6"] " imagemask"} {
      color: @tertiary-fixed-dim;
    }
    ${each mascots " imagemask"}, ${each mascots " .image-mask"} {
      ${recolored "cookie"}
    }
    ${each mascots " imagemask"} {
      color: @primary-fixed-dim;
    }
    /* The mascot is larger than its shape. Its icons are already cut where it is inside */
    ${each (map (app: ".notification-row${app}:not(.photo)") mascots) " .image"} {
      margin: -8px;
      -gtk-icon-size: 80px;
    }
    .notification.critical imagemask {
      color: ${
      if mode == "dark"
      then "@error"
      else "alpha(@error, 0.5)"
    };
    }
    .notification-row.photo imagemask {
      background-image: none;
    }

    /* --- Album: its cover also fades in from the right --- */
    .image-backdrop {
      opacity: 0;
    }
    ${each players " .image-backdrop"} {
      margin-left: 170px;
      opacity: 1;
    }
    /* Covers are square, so only their corners are cut. The radius of the card without its padding */
    ${each players " .image-mask"} {
      border-radius: 16px;
      background: black;
    }
    ${each players " .notification"} {
      --card: ${album.card};
      --on-card: ${album.text};
      --dim: ${album.dim};
    }
    ${each players " .notification-foreground"} {
      background: linear-gradient(to right, var(--card) 172px, alpha(var(--card), 0.8) 65%, alpha(var(--card), 0.3));
    }
    /* Keeps the text off the clearest part of it */
    ${each players " .text-box"} {
      margin-right: 72px;
    }
    ${each players " .notification-action button"} {
      background: ${album.button};
      color: ${album.text};
    }
    ${each players " .notification-action button:hover"} {
      background: ${album.accent};
      color: ${album.onAccent};
    }

    /* --- Text --- */
    .summary {
      font-size: 15px;
      font-weight: 700;
    }
    .body {
      margin-top: 2px;
      color: var(--dim);
    }
    .time {
      margin-top: 2px;
      font-size: 12px;
      color: var(--dim);
      transition: opacity 150ms ease;
    }
    /* Makes room for the close button */
    .notification-background:hover .time,
    .notification-group.collapsed:hover .time {
      opacity: 0;
    }
    .close-button {
      /* The border is for clicks only, as more would cover the text */
      min-width: 22px;
      min-height: 22px;
      margin: 9px 11px 0 0;
      border: 4px solid transparent;
      border-radius: 15px;
      background: @surface-container-highest;
      background-clip: padding-box;
      color: @on-surface;
      -gtk-icon-size: 14px;
      transition: border-radius ${spring 250 1.6}, background-color 150ms ease;
    }
    /* That of a group is outside the margin of its cards */
    .notification-group-close-button .close-button {
      margin: 13px ${px (edge + 11)} 0 0;
    }
    .close-button:hover {
      border-radius: 11px;
      background-color: @primary;
      color: @on-primary;
    }

    /* --- Buttons. Actions are a connected group --- */
    .notification-alt-actions {
      padding: 0 11px 12px 11px;
    }
    .notification-action {
      padding: 0 1px;
    }
    ${each buttons ""} {
      min-height: 40px;
      padding: 0 16px;
      border-radius: 8px;
      background: @secondary-container;
      color: @on-secondary-container;
      font-weight: 600;
      transition: background-color 150ms ease, border-radius ${spring 300 1.5};
    }
    .notification-action:first-child button {
      border-top-left-radius: 20px;
      border-bottom-left-radius: 20px;
    }
    .notification-action:last-child button {
      border-top-right-radius: 20px;
      border-bottom-right-radius: 20px;
    }
    ${each buttons ":hover"} {
      border-radius: 20px;
      background: @primary;
      color: @on-primary;
    }
    ${each buttons ":active"} {
      border-radius: 12px;
    }
    .notification.critical .notification-action button {
      background: @error;
      color: @on-error;
    }

    /* --- Progress --- */
    wavyprogress {
      margin: 4px 8px 4px 78px;
      color: @primary;
    }
    wavyprogress .track {
      color: @secondary-container;
    }
    .notification.critical wavyprogress {
      color: @error;
    }
    .notification.critical wavyprogress .track {
      color: alpha(@error, 0.3);
    }

    /* --- Image in the text --- */
    picture {
      border-radius: 16px;
    }

    /* --- Reply --- */
    .inline-reply {
      margin-top: 4px;
    }
    .inline-reply entry,
    .hc-draft-entry {
      min-height: 40px;
      padding: 0 16px;
      background: @surface-container-high;
      color: @on-surface;
      caret-color: @primary;
    }
    .inline-reply entry {
      border-radius: 20px 8px 8px 20px;
    }
    .inline-reply-button {
      margin-left: 2px;
      border-radius: 8px 20px 20px 8px;
      background: @primary;
      color: @on-primary;
    }
    .inline-reply-button:disabled {
      background: @surface-container-high;
      color: @outline;
    }
    .inline-reply entry:focus-within,
    .hc-draft-entry:focus-within {
      box-shadow: inset 0 0 0 2px @primary;
    }
    placeholder {
      color: @outline;
    }
    selection {
      background: @primary;
      color: @on-primary;
    }

    /* --- What Computer adds --- */
    .hc-enrichment {
      margin: 0 12px 12px 12px;
      padding: 8px;
      border-radius: 16px;
      background: @primary-container;
      color: @on-primary-container;
    }
    .hc-context-note {
      margin: 4px 8px 2px 8px;
      font-size: 13px;
    }
    .hc-context-icon {
      min-width: 15px;
      margin-right: 0;
      /* In place of its character */
      color: transparent;
      background: url("${dir}/spark.svg") center 2px / 15px 15px no-repeat;
    }
    .hc-context-icon + .hc-context-note {
      margin-left: 0;
    }
    .hc-draft-entry {
      border-radius: 8px;
      background: @surface;
    }
    .hc-draft-action {
      background: @primary;
      color: @on-primary;
    }

    /* --- Control center: its title is a pill --- */
    .control-center {
      padding-top: ${px edge};
    }
    .widget-title {
      margin: 0 ${px edge} 12px ${px side};
      padding: 10px 10px 10px 26px;
      border-radius: 34px;
      background: @primary-container;
      color: @on-primary-container;
      box-shadow: ${shadow};
    }
    .widget-title label {
      font-size: 22px;
      font-weight: 700;
    }
    .widget-title button {
      min-width: 48px;
      min-height: 48px;
      ${image "button" 48}
      color: @on-primary;
    }
    .widget-title button label {
      font-size: 18px;
      color: inherit;
    }
    .widget-title button:hover {
      ${image "button-hover" 48}
    }
    .widget-title button:disabled {
      ${image "button-disabled" 48}
      color: alpha(@on-primary-container, 0.5);
    }
    .widget-title .control-center-dnd-button {
      margin-right: 6px;
      ${image "toggle" 48}
      color: @on-primary-container;
    }
    .widget-title .control-center-dnd-button:hover {
      ${image "toggle-hover" 48}
    }
    .widget-title .control-center-dnd-button:checked {
      ${image "button" 48}
      color: @on-primary;
    }

    /* --- Collapsed group: those behind the newest only show an edge --- */
    ${stacked}:not(:last-child) .notification > * {
      opacity: 0;
    }
    ${stacked}:nth-last-child(2) .notification {
      background: color-mix(in srgb, var(--on-card) 24%, var(--card));
    }
    ${stacked}:nth-last-child(n+3) .notification {
      background: color-mix(in srgb, var(--on-card) 38%, var(--card));
    }
    /* A soft shadow would hide the edges, so only the lowest has one */
    ${stacked}:not(:first-child) .notification {
      box-shadow: 0 1px 2px alpha(black, 0.4);
    }
    .notification-group-count {
      min-width: 14px;
      min-height: 22px;
      padding: 0 4px;
      border-radius: 11px;
      background: @primary;
      color: @on-primary;
      font-size: 12px;
      font-weight: 800;
    }
    .notification-group-count.badge {
      margin: 10px 0 0 ${px (side + 6)};
      border: 3px solid @surface;
      border-radius: 14px;
      background-clip: padding-box;
    }
    .notification-group.critical .badge {
      border-color: @error-container;
      background-color: @error;
      color: @on-error;
    }

    /* --- Expanded group: a connected list --- */
    .notification-group-headers,
    .notification-group-buttons {
      margin: 4px 0 8px ${px side};
      padding: 6px;
      border-radius: 20px;
      background: @surface;
      color: @on-surface;
      box-shadow: 0 1px 3px alpha(black, 0.36);
    }
    .notification-group-headers {
      padding: 6px 8px 6px 12px;
    }
    .notification-group-buttons {
      margin-right: ${px edge};
    }
    .notification-group-icon {
      margin-right: 4px;
      -gtk-icon-size: 22px;
    }
    .notification-group-header {
      margin-right: 6px;
      font-size: 15px;
      font-weight: 700;
    }
    .notification-group-buttons button {
      min-width: 28px;
      min-height: 28px;
      border-radius: 14px;
      background: @secondary-container;
      color: @on-secondary-container;
      -gtk-icon-size: 16px;
      transition: background-color 150ms ease, border-radius ${spring 250 1.6};
    }
    .notification-group-buttons button:hover {
      border-radius: 9px;
      background: @primary;
      color: @on-primary;
    }
    ${expanded}:not(:first-child) .notification-background {
      margin-bottom: 0;
    }
    ${expanded}:not(:last-child) .notification-background {
      margin-top: 3px;
    }
    ${expanded}:not(:first-child) .notification {
      border-bottom-left-radius: 8px;
      border-bottom-right-radius: 8px;
    }
    ${expanded}:not(:last-child) .notification {
      border-top-left-radius: 8px;
      border-top-right-radius: 8px;
    }
    .notification-group:focus-visible .notification-row:last-child .notification {
      outline: 2px solid @primary;
      outline-offset: -2px;
    }

    /* --- Nothing there --- */
    .control-center-list-placeholder {
      padding: 28px 40px 26px 40px;
      border-radius: 48px;
      background: @surface;
      box-shadow: ${shadow};
    }
    .control-center-list-placeholder image {
      min-width: 148px;
      min-height: 148px;
      /* In place of its icon */
      color: transparent;
      background: url("${mascot}") center 9px / 122px 122px no-repeat, url("${dir}/empty.svg") center / 148px 148px no-repeat;
    }
    .control-center-list-placeholder label {
      font-size: 18px;
      font-weight: 700;
      color: @on-surface;
    }
  ''

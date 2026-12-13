/*
Custom Plymouth `two-step` boot theme: a soot sprite stoking a copper NixOS furnace.

The 90-frame Blender render (30 fps seamless 3.0 s loop) is stored in git as a
single cropped VP9+alpha WebM (~1.3 MiB instead of 20.6 MiB of raw PNGs) and
decoded + quantized into PNGs at build time for the initrd (~4–5 MiB vs ~14.5 MiB
for adi1090x's owl).

To regenerate assets/plymouth/soot-furnace.webm from Blender PNG frames:
  ffmpeg -y -framerate 30 -i "frames/frame_%04d.png" \
    -vf "crop=540:272:15:67" \
    -c:v libvpx-vp9 -pix_fmt yuva420p -crf 18 -b:v 0 -auto-alt-ref 0 \
    assets/plymouth/soot-furnace.webm
*/
{
  lib,
  stdenvNoCC,
  writeText,
  ffmpeg-headless,
  pngquant,
  oxipng,
  plymouth,
  themeName ? "soot-furnace",
  backgroundColor ? "000000",
}: let
  bgHex = lib.toLower backgroundColor;
  plymouthTemplate = writeText "${themeName}.plymouth.in" ''
    [Plymouth Theme]
    Name=Soot Furnace
    Description=Soot sprite stoking a NixOS furnace
    ModuleName=two-step

    [two-step]
    Font=DejaVu Sans 12
    TitleFont=DejaVu Sans 24
    ImageDir=@themeDir@
    DialogHorizontalAlignment=.5
    DialogVerticalAlignment=.5
    TitleHorizontalAlignment=.5
    TitleVerticalAlignment=.382
    HorizontalAlignment=.5
    VerticalAlignment=.5
    WatermarkHorizontalAlignment=.5
    WatermarkVerticalAlignment=.96
    Transition=none
    TransitionDuration=0.0
    BackgroundStartColor=0x${bgHex}
    BackgroundEndColor=0x${bgHex}
    ProgressBarBackgroundColor=0x3d3832
    ProgressBarForegroundColor=0xdb8c4b
    MessageBelowAnimation=true

    [boot-up]
    UseEndAnimation=false

    [shutdown]
    UseEndAnimation=false

    [reboot]
    UseEndAnimation=false

    [updates]
    UseEndAnimation=false
    SuppressMessages=true
    ProgressBarShowPercentComplete=true
    UseProgressBar=true
    Title=Installing Updates...
    SubTitle=Do not turn off your computer

    [system-upgrade]
    UseEndAnimation=false
    SuppressMessages=true
    ProgressBarShowPercentComplete=true
    UseProgressBar=true
    Title=Upgrading System...
    SubTitle=Do not turn off your computer

    [firmware-upgrade]
    UseEndAnimation=false
    SuppressMessages=true
    ProgressBarShowPercentComplete=true
    UseProgressBar=true
    Title=Upgrading Firmware...
    SubTitle=Do not turn off your computer

    [system-reset]
    UseEndAnimation=false
    SuppressMessages=true
    ProgressBarShowPercentComplete=true
    UseProgressBar=true
    Title=Resetting System...
    SubTitle=Do not turn off your computer
  '';
in
  stdenvNoCC.mkDerivation {
    pname = "${themeName}-plymouth-theme";
    version = "1.0.0";

    src = ../assets/plymouth/soot-furnace.webm;
    dontUnpack = true;

    nativeBuildInputs = [
      ffmpeg-headless
      pngquant
      oxipng
    ];

    buildPhase = ''
      runHook preBuild

      mkdir -p frames
      # -c:v libvpx-vp9 MUST precede -i so ffmpeg decodes the WebM alpha plane.
      ffmpeg -nostdin -loglevel error \
        -c:v libvpx-vp9 -i "$src" \
        -pix_fmt rgba \
        "frames/throbber-%04d.png"

      # Full 8-bit RGBA palette quantization (preserves smooth anti-aliased alpha),
      # then lossless PNG crushing to keep the initrd small on 512 MiB ESPs.
      pngquant 256 --speed 1 --strip --force --ext .png frames/throbber-*.png
      oxipng -q -o 4 --strip safe frames/throbber-*.png

      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall

      themeDir="$out/share/plymouth/themes/${themeName}"
      mkdir -p "$themeDir"

      cp frames/throbber-*.png "$themeDir/"

      # Reuse Plymouth's stock dialog & keyboard indicator sprites for LUKS prompts.
      for asset in bullet.png entry.png lock.png capslock.png keyboard.png keymap-render.png; do
        cp "${plymouth}/share/plymouth/themes/spinner/$asset" "$themeDir/"
      done

      substitute "${plymouthTemplate}" "$themeDir/${themeName}.plymouth" \
        --replace-fail "@themeDir@" "$themeDir"

      runHook postInstall
    '';

    meta = {
      description = "Custom Plymouth two-step boot splash theme (soot sprite stoking a NixOS furnace)";
      platforms = lib.platforms.linux;
    };
  }

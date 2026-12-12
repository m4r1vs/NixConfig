{runCommand}:
# Install the 512x512 mascot PNGs into the hicolor icon theme so SwayNC
# resolves them via GtkIconTheme (full-res GdkTexture + GPU trilinear
# mipmapping at any display scale) instead of pre-downscaling file paths to
# 64x64 logical pixels via gdk-pixbuf.
runCommand "nix-mascot-icons" {} ''
  dir="$out/share/icons/hicolor/512x512/apps"
  mkdir -p "$dir"
  for png in ${../assets/nix-flake}/*.png; do
    cp "$png" "$dir/nix-mascot-$(basename "$png")"
  done
  test -f "$dir/nix-mascot-default.png"
''

{runCommand}:
# The mascot as it looks in notifications: climbing out of the shape behind it,
# rendered by scripts/nix_flake/notification_icons.py in the Blender repository.
# The names are those of the plain icons, which this replaces for SwayNC only.
runCommand "nix-mascot-notification-icons" {} ''
  dir="$out/share/icons/hicolor/512x512/apps"
  mkdir -p "$dir"
  for png in ${../assets/nix-flake/notifications}/*.png; do
    cp "$png" "$dir/nix-mascot-$(basename "$png")"
  done
  mv "$dir/nix-mascot-professor.png" "$dir/hey-computer.png"
''

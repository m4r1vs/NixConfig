# The menus of wayland-shell that depend on this configuration, see src/lib.rs.
# home-manager/modules/menus registers them.
{
  lib,
  rustPlatform,
  curl,
  # The source of marius-wayland-shell, for its protocol crate
  shellSrc,
}:
rustPlatform.buildRustPackage {
  pname = "menus";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [./Cargo.toml ./Cargo.lock ./src ./tests ./test];
  };
  cargoLock.lockFile = ./Cargo.lock;
  # At the desk: ln -s ~/Projects/marius-wayland-shell shell
  postPatch = ''
    ln -s ${shellSrc} shell
    patchShebangs test
  '';
  # The tests start fake programs, and curl against a server of their own
  nativeCheckInputs = [curl];
  # The builder has no session and no network, so they may (test::isolated)
  preCheck = "export ISOLATED=1";
  meta = {
    description = "Menus of wayland-shell that depend on NixConfig";
    license = lib.licenses.mit;
    mainProgram = "menus";
    platforms = lib.platforms.linux;
  };
}

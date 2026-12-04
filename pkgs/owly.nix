{
  lib,
  rustPlatform,
  fetchFromGitHub,
  hostapd,
}:
rustPlatform.buildRustPackage {
  pname = "owly";
  version = "0.5.0";

  src = fetchFromGitHub {
    owner = "t4t5";
    repo = "owly";
    rev = "9d4b0fe23ba0625922eb500115093a0d738da749";
    hash = "sha256-8OZvLsMlPrvcNdjzZZDjH9VOWb7DBGUexEAhFhpPN0s=";
  };

  # Backport of PR #149 (8f154eb): stock-kernel 5 GHz injection quirks
  # (tx_pae_fixrate + ap_peer_sta) for MediaTek mt7921e / MT7922 cards.
  patches = [
    ../patches/owly-mt7921e-5ghz-quirks.patch
  ];

  cargoHash = "sha256-WuwxBZn9f+nUTMKy+6I+kC1WyzVupisqcX6pu+2SB+o=";

  # Where hostapd is, for owlyd's default.
  env.OWLY_HOSTAPD = "${hostapd}/bin/hostapd";

  buildPhase = ''
    runHook preBuild
    cargo build --frozen --release -p owlyd -p owly-cli
    runHook postBuild
  '';

  # Workspace tests include network namespace tests that cannot run in the Nix sandbox.
  doCheck = false;

  installPhase = ''
    runHook preInstall
    PREFIX=$out TARGET=target \
      LICENSEDIR=$out/share/licenses/owly DOCDIR=$out/share/doc/owly \
      sh packaging/install.sh owly
    runHook postInstall
  '';

  meta = {
    description = "AirDrop's Wi-Fi radio on Linux: AWDL in userspace, the owlyd radio service, and the owly CLI";
    homepage = "https://github.com/t4t5/owly";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "owly";
  };
}

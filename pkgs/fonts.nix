{
  stdenv,
  fetchurl,
  fetchFromGitHub,
  nerd-font-patcher,
}: {
  reforma-fonts = stdenv.mkDerivation {
    pname = "reforma-fonts";
    version = "2018";
    src = ../assets/fonts/reforma;
    dontUnpack = true;
    installPhase = ''
      runHook preInstall

      mkdir -p "$out/share/fonts/opentype/Reforma 1918"
      cp $src/1918/*.otf "$out/share/fonts/opentype/Reforma 1918"
      mkdir -p "$out/share/fonts/opentype/Reforma 1969"
      cp $src/1969/*.otf "$out/share/fonts/opentype/Reforma 1969"
      mkdir -p "$out/share/fonts/opentype/Reforma 2018"
      cp $src/2018/*.otf "$out/share/fonts/opentype/Reforma 2018"

      runHook postInstall
    '';
  };

  fcsp-fonts = stdenv.mkDerivation {
    pname = "fcsp-fonts";
    version = "1.0";
    src = ../assets/fonts/fcsp;
    dontUnpack = true;
    installPhase = ''
      runHook preInstall

      mkdir -p "$out/share/fonts/truetype"
      cp $src/*.ttf "$out/share/fonts/truetype"

      runHook postInstall
    '';
  };

  apple-color-emoji = stdenv.mkDerivation {
    pname = "apple-color-emoji";
    version = "26-20260722";
    src = fetchurl {
      url = "https://github.com/samuelngs/apple-emoji-ttf/releases/download/macos-26-20260722-484daf4e/AppleColorEmoji-Linux.ttf";
      hash = "sha256-43x69iZaxKCvbVe8ZehhCad22ZZug0MzRVf2PaSCUW8=";
    };
    dontUnpack = true;
    installPhase = ''
      runHook preInstall

      mkdir -p "$out/share/fonts/truetype"
      cp $src "$out/share/fonts/truetype/AppleColorEmoji.ttf"

      runHook postInstall
    '';
  };

  samsung-clock-font = stdenv.mkDerivation {
    pname = "samsung-clock-font";
    version = "1.0";
    src = ../assets/fonts/samsung/samsung-clock-classic.ttf;
    dontUnpack = true;
    installPhase = ''
      runHook preInstall

      mkdir -p "$out/share/fonts/truetype"
      cp $src "$out/share/fonts/truetype/SamsungClockClassic.ttf"

      runHook postInstall
    '';
  };

  sf-pro-nerd-font = stdenv.mkDerivation {
    pname = "sf-pro-nerd-font";
    version = "0-unstable-8bfea09";
    src = fetchFromGitHub {
      owner = "sahibjotsaggu";
      repo = "San-Francisco-Pro-Fonts";
      rev = "8bfea09aa6f1139479f80358b2e1e5c6dc991a58";
      hash = "sha256-mAXExj8n8gFHq19HfGy4UOJYKVGPYgarGd/04kUIqX4=";
    };
    nativeBuildInputs = [
      nerd-font-patcher
    ];
    installPhase = ''
      runHook preInstall

      rm SF-Pro-Rounded*.otf

      find \( -name \*.otf \) -execdir nerd-font-patcher --no-progressbars -c {} \;

      mkdir -p "$out/share/fonts/opentype/SFProText Nerd Font"
      cp ./SFProTextNerdFont*.otf "$out/share/fonts/opentype/SFProText Nerd Font"
      mkdir -p "$out/share/fonts/opentype/SFProDisplay Nerd Font"
      cp ./SFProDisplayNerdFont*.otf "$out/share/fonts/opentype/SFProDisplay Nerd Font"

      runHook postInstall
    '';
  };
}

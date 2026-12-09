{
  lib,
  stdenvNoCC,
  fetchzip,
}:
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "win32yank";
  version = "0.1.1";

  src = fetchzip {
    url = "https://github.com/equalsraf/win32yank/releases/download/v${finalAttrs.version}/win32yank-x64.zip";
    hash = "sha256-4ivE1cYZhYs4ibx5oiYMOhbse9bdOomk7RjgdVl5lD0=";
    stripRoot = false;
  };

  dontStrip = true;
  dontPatchELF = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 win32yank.exe "$out/bin/win32yank.exe"
    ln -s win32yank.exe "$out/bin/win32yank"
    install -Dm644 LICENSE "$out/share/licenses/win32yank/LICENSE"
    runHook postInstall
  '';

  meta = {
    description = "Windows clipboard tool for WSL";
    homepage = "https://github.com/equalsraf/win32yank";
    license = lib.licenses.isc;
    platforms = ["x86_64-linux"];
    mainProgram = "win32yank.exe";
  };
})

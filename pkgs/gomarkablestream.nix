{
  lib,
  buildGoModule,
  fetchFromGitHub,
}:
buildGoModule (finalAttrs: {
  pname = "gomarkablestream";
  version = "1.5.0";

  src = fetchFromGitHub {
    owner = "owulveryck";
    repo = "goMarkableStream";
    tag = "v${finalAttrs.version}";
    hash = "sha256-AAB4I36YNoq30WVpCKerWJDbFlWJ+CtTJ7HT54hox3E=";
  };

  patches = [
    ../patches/gomarkablestream-rm2-dynamic-fb.patch
  ];

  vendorHash = "sha256-CycnQghyJ5JWSZ3olKneAylvx8deQz75Nt9jiNys4ao=";

  # Cross-compile a static ARMv7 Linux lite binary (no tailscale tag) for deployment
  # to the reMarkable 2 tablet; overrides go's setupHook GOOS/GOARCH so it builds
  # identically on both x86_64-linux and aarch64-darwin.
  buildPhase = ''
    runHook preBuild
    CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 \
      go build -trimpath -ldflags="-s -w" -o gomarkablestream-RM2-lite .
    runHook postBuild
  '';

  # Target binary is ARMv7 Linux (cannot run tests or host strip/patchelf on x86_64/darwin).
  doCheck = false;
  dontStrip = true;
  dontPatchELF = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 gomarkablestream-RM2-lite \
      "$out/share/gomarkablestream/gomarkablestream-RM2-lite"
    runHook postInstall
  '';

  meta = {
    description = "Screen streaming server for reMarkable 2 (static ARMv7 lite build with dynamic RM2 framebuffer patch)";
    homepage = "https://github.com/owulveryck/goMarkableStream";
    license = lib.licenses.mit;
  };
})

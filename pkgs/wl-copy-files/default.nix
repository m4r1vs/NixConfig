{
  lib,
  stdenv,
  pkg-config,
  wayland,
  wayland-protocols,
  wayland-scanner,
  wlr-protocols,
}:
stdenv.mkDerivation {
  pname = "wl-copy-files";
  version = "0.1.0";

  src = ./.;

  nativeBuildInputs = [
    pkg-config
    wayland-scanner
  ];

  buildInputs = [
    wayland
  ];

  buildPhase = ''
    runHook preBuild

    ext_xml="${wayland-protocols}/share/wayland-protocols/staging/ext-data-control/ext-data-control-v1.xml"
    wlr_xml="${wlr-protocols}/share/wlr-protocols/unstable/wlr-data-control-unstable-v1.xml"

    wayland-scanner client-header "$ext_xml" ext-data-control-v1-client-protocol.h
    wayland-scanner private-code "$ext_xml" ext-data-control-v1-protocol.c
    wayland-scanner client-header "$wlr_xml" wlr-data-control-unstable-v1-client-protocol.h
    wayland-scanner private-code "$wlr_xml" wlr-data-control-unstable-v1-protocol.c

    $CC -O2 -Wall -Wextra -Werror -std=c11 \
      -I. \
      wl-copy-files.c \
      ext-data-control-v1-protocol.c \
      wlr-data-control-unstable-v1-protocol.c \
      $(pkg-config --cflags --libs wayland-client) \
      -o wl-copy-files

    runHook postBuild
  '';

  doCheck = true;
  checkPhase = ''
    runHook preCheck

    bin="$PWD/wl-copy-files"
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT

    # Regular file with spaces, #, %, ?, &, quotes, and UTF-8 characters
    f_special="$tmp/hello world #1 %20 ?a=b&c 'ü' 日本語.txt"
    touch "$f_special"

    # Leading-dash filename (requires --)
    f_dash="$tmp/-leading-dash.png"
    touch "$f_dash"

    # Symlink (must preserve symlink path instead of dereferencing target)
    f_target="$tmp/real_target.pdf"
    f_link="$tmp/pretty link.pdf"
    touch "$f_target"
    ln -s "$f_target" "$f_link"

    # Verify single special file text/uri-list (exact CRLF + RFC 3986 percent-encoding)
    expected_uri="file://$tmp/hello%20world%20%231%20%2520%20%3Fa%3Db%26c%20%27%C3%BC%27%20%E6%97%A5%E6%9C%AC%E8%AA%9E.txt"
    got_uri="$("$bin" --print-uri-list -- "$f_special" | od -An -tx1 | tr -d ' \n')"
    exp_uri_hex="$(printf '%s\r\n' "$expected_uri" | od -An -tx1 | tr -d ' \n')"
    if [ "$got_uri" != "$exp_uri_hex" ]; then
      echo "FAIL: single text/uri-list mismatch" >&2
      "$bin" --print-uri-list -- "$f_special" >&2
      exit 1
    fi

    # Verify multiple files including leading-dash and symlink, plus relative path normalization
    expected_dash="file://$tmp/-leading-dash.png"
    expected_link="file://$tmp/pretty%20link.pdf"
    mkdir -p "$tmp/sub"
    got_multi_uri="$(cd "$tmp" && "$bin" --print-uri-list -- "./-leading-dash.png" "sub/../pretty link.pdf" | od -An -tx1 | tr -d ' \n')"
    exp_multi_uri="$(printf '%s\r\n%s\r\n' "$expected_dash" "$expected_link" | od -An -tx1 | tr -d ' \n')"
    if [ "$got_multi_uri" != "$exp_multi_uri" ]; then
      echo "FAIL: multi text/uri-list mismatch" >&2
      exit 1
    fi

    # Verify x-special/gnome-copied-files (LF-separated, copy header, no trailing newline)
    got_gnome="$(cd "$tmp" && "$bin" --print-gnome -- "./-leading-dash.png" "sub/../pretty link.pdf" | od -An -tx1 | tr -d ' \n')"
    exp_gnome="$(printf 'copy\n%s\n%s' "$expected_dash" "$expected_link" | od -An -tx1 | tr -d ' \n')"
    if [ "$got_gnome" != "$exp_gnome" ]; then
      echo "FAIL: x-special/gnome-copied-files mismatch" >&2
      exit 1
    fi

    # Verify error handling on missing path and zero arguments
    if "$bin" --print-uri-list -- "$tmp/does-not-exist" >/dev/null 2>&1; then
      echo "FAIL: expected nonexistent path to fail" >&2
      exit 1
    fi
    if "$bin" >/dev/null 2>&1; then
      echo "FAIL: expected empty invocation to fail" >&2
      exit 1
    fi

    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 wl-copy-files "$out/bin/wl-copy-files"
    runHook postInstall
  '';

  meta = {
    description = "Copy files onto the Wayland clipboard as text/uri-list and x-special/gnome-copied-files";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "wl-copy-files";
  };
}

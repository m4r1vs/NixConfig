# macOS ties a privacy grant (Accessibility, ...) to the program's signature.
# An ad hoc signature is only the hash of that build, and a bare binary is also
# remembered by its store path, so every update lost the grant. This installs
# copies signed with our own certificate at fixed paths, where the grant stays
# valid for every build that is signed with the same key.
{
  config,
  lib,
  pkgs,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.configured.codeSigning;
  hmCfg = config.home-manager.users.${systemArgs.username};

  installSigned = pkgs.writeShellApplication {
    name = "install-signed-programs";
    runtimeInputs = [pkgs.age pkgs.coreutils pkgs.gnugrep pkgs.rcodesign];
    text = ''
      state=/var/db/nix-code-signing
      uid=$(id -u ${escapeShellArg systemArgs.username})
      staging=
      trap '[ -z "$staging" ] || rm -rf "$staging"' EXIT

      # Every step is chained: errexit is off inside a condition
      sign() { # <copy> <identifier>
        # The key only passes through the pipe, never onto the disk
        age --decrypt -i /etc/ssh/ssh_host_ed25519_key ${cfg.identity} |
          rcodesign sign --pem-source /dev/stdin --timestamp-url none \
            --binary-identifier "$2" "$1" >"$staging/log" 2>&1 &&
          /usr/bin/codesign --verify --strict --deep "$1" &&
          /usr/bin/codesign -d -r- "$1" 2>/dev/null | grep -q 'certificate root = H"'
      }

      # A running program keeps its old files, so swap by renaming
      swap() { # <copy> <target>
        if [ -e "$2" ]; then mv "$2" "$staging/old" || return; fi
        mv "$1" "$2"
      }

      install_signed() { # <name> <source> <target> <identifier> <launchd label>
        local name=$1 source target=$3 want copy
        source=$(readlink -f "$2")
        want="$source ${cfg.identity}"
        if [ -e "$target" ] && [ "$(cat "$state/$name" 2>/dev/null)" = "$want" ] &&
          /usr/bin/codesign --verify --strict "$target" 2>/dev/null; then
          return
        fi

        echo "signing $name..." >&2
        mkdir -p "$state" "$(dirname "$target")"
        staging=$(mktemp -d "$(dirname "$target")/.nix-code-signing.XXXXXX")
        copy="$staging/$(basename "$target")"
        cp -R "$source" "$copy"
        chmod -R u+w "$copy"
        if sign "$copy" "$4"; then
          swap "$copy" "$target"
          printf '%s' "$want" >"$state/$name"
        else
          echo "warning: could not sign $name" >&2
          cat "$staging/log" >&2 || true
          if [ ! -e "$target" ]; then
            # Better without its grants than not running at all
            rm -rf "$copy"
            cp -R "$source" "$target"
          fi
          rm -rf "$staging"
          staging=
          return
        fi
        rm -rf "$staging"
        staging=

        # The path in the launchd agent stays the same, so nothing else
        # would restart it
        if /bin/launchctl print "gui/$uid/$5" 2>/dev/null | grep -qF "$target"; then
          /bin/launchctl kickstart -k "gui/$uid/$5" || true
        fi
      }

      ${concatStringsSep "\n" (mapAttrsToList (name: program:
        "install_signed "
        + escapeShellArgs [name program.source program.target program.identifier program.agent])
      cfg.programs)}
    '';
  };
in {
  options.configured.codeSigning = {
    enable = mkEnableOption "signed copies of programs that need macOS privacy grants";

    identity = mkOption {
      type = types.path;
      default = ../../../secrets/nix-code-signing.age;
      description = ''
        Private key and self-signed code signing certificate (PEM), encrypted
        for the host key. A new certificate means granting everything again.
      '';
    };

    programs = mkOption {
      default = {};
      description = "Programs to sign and install outside the store at every activation that changes them.";
      type = types.attrsOf (types.submodule {
        options = {
          source = mkOption {
            type = types.str;
            description = "App bundle or binary in the store.";
          };
          target = mkOption {
            type = types.str;
            description = "Where the signed copy goes. Start the program from here.";
          };
          identifier = mkOption {
            type = types.str;
            description = "Signing identifier; the bundle ID for an app.";
          };
          agent = mkOption {
            type = types.str;
            description = "Label of the user's launchd agent to restart after an update.";
          };
        };
      });
    };
  };

  config = mkMerge [
    {
      # The agent is in home-manager/modules/darwin-shims.nix
      configured.codeSigning.programs.nix = mkIf hmCfg.programs.configured.darwin-shims.enable {
        source = "${pkgs.darwin-shims}/Applications/Nix.app";
        target = "/Applications/Nix.app";
        identifier = "dev.niveri.DarwinShims";
        agent = "org.nix-community.home.darwin-shims";
      };
      # The agent is in home-manager/modules/hey-computer.nix
      configured.codeSigning.programs.hey-computer-viewer = mkIf hmCfg.programs.configured.hey-computer.enable {
        source = "${pkgs.hey-computer-viewer-darwin}/Applications/Hey Computer.app";
        target = "/Applications/Hey Computer.app";
        identifier = "io.github.m4r1vs.hey-computer-viewer";
        agent = "org.nix-community.home.hey-computer-viewer";
      };
    }
    (mkIf (cfg.enable && cfg.programs != {}) {
      # Before the launchd agents are set up, which start the signed copies
      system.activationScripts.extraActivation.text = ''
        ${getExe installSigned} || echo "warning: installing the signed programs failed" >&2
      '';
    })
  ];
}

{
  config,
  helpers,
  host,
  lib,
  pkgs,
  scripts,
  systemArgs,
  ...
}: let
  inherit (host) isDarwin;
  flakeDir = lib.escapeShellArg host.flakePath;
  hostFlakeAttr = lib.escapeShellArg "${host.flakePath}#nixosConfigurations.${systemArgs.hostname}.config.system.build.toplevel";

  # Shared helpers for network/DNS readiness after wake-from-sleep and
  # cadence enforcement (used when weekly/monthly schedules trigger daily).
  networkAndCadenceHelpers =
    # bash
    ''
      STATE_DIR="''${XDG_STATE_HOME:-$HOME/.local/state}/auto-upgrade"
      STAMP_FILE="$STATE_DIR/last-success"
      MIN_INTERVAL_SECS="''${AUTO_UPGRADE_MIN_INTERVAL_SECS:-0}"
      IS_SCHEDULED="''${AUTO_UPGRADE_SCHEDULED:-0}"

      mark_success() {
        mkdir -p -- "$STATE_DIR"
        date +%s > "$STAMP_FILE"
      }

      cadence_skip_if_recent() {
        local force_pending="''${1:-0}"
        if [ "$force_pending" -eq 1 ]; then
          return 0
        fi
        if ! [[ "$MIN_INTERVAL_SECS" =~ ^[0-9]+$ ]] || [ "$MIN_INTERVAL_SECS" -le 0 ]; then
          return 0
        fi
        if [ -r "$STAMP_FILE" ]; then
          local last_ts now_ts
          read -r last_ts < "$STAMP_FILE" 2>/dev/null || last_ts=""
          now_ts="$(date +%s)"
          if [[ "$last_ts" =~ ^[0-9]+$ ]] && [ $((now_ts - last_ts)) -lt "$MIN_INTERVAL_SECS" ]; then
            exit 0
          fi
        fi
      }

      # Run a git command that may authenticate over SSH while keeping its
      # output in the journal. Returns 75 on temporary SSH agent failures
      # (locked, refused, or timed out waiting for approval) so scheduled
      # runs can defer cleanly to the next tick.
      run_git_ssh() {
        local log_file status
        log_file="$(mktemp)"
        status=0
        "$@" >"$log_file" 2>&1 || status=$?
        cat "$log_file" >&2
        if [ "$status" -eq 0 ]; then
          rm -f -- "$log_file"
          return 0
        fi
        if grep -qE 'communication with agent failed|agent refused operation|Error connecting to agent|Permission denied \(publickey\)' "$log_file"; then
          rm -f -- "$log_file"
          return 75
        fi
        rm -f -- "$log_file"
        return "$status"
      }

      fetch_upstream() {
        local upstream="$1"
        local remote url
        remote="''${upstream%%/*}"
        url="$(git remote get-url "$remote" 2>/dev/null || true)"
        case "$url" in
          git@github.com:* | ssh://git@github.com/*)
            # Public GitHub repos can fetch anonymously over HTTPS without
            # waking 1Password's SSH agent; fall back to SSH for private repos.
            if GIT_TERMINAL_PROMPT=0 git \
              -c "url.https://github.com/.insteadOf=git@github.com:" \
              -c "url.https://github.com/.insteadOf=ssh://git@github.com/" \
              fetch --quiet "$remote" 2>/dev/null; then
              return 0
            fi
            ;;
        esac
        run_git_ssh git fetch "$remote"
      }

      ${lib.optionalString (!isDarwin) ''
        session_is_locked() {
          if pgrep -x hyprlock >/dev/null 2>&1; then
            return 0
          fi
          local current_user session_id fallback_sid active_graphical_sid graphical_sid sid stype sstate locked_hint
          current_user="''${USER:-$(id -un)}"
          session_id="''${XDG_SESSION_ID:-}"
          if [ -z "$session_id" ]; then
            fallback_sid=""
            active_graphical_sid=""
            graphical_sid=""
            while IFS= read -r sid; do
              [ -n "$sid" ] || continue
              [ -n "$fallback_sid" ] || fallback_sid="$sid"
              stype="$(loginctl show-session "$sid" -p Type --value 2>/dev/null || true)"
              sstate="$(loginctl show-session "$sid" -p State --value 2>/dev/null || true)"
              if [ "$stype" = "wayland" ] || [ "$stype" = "x11" ]; then
                [ -n "$graphical_sid" ] || graphical_sid="$sid"
                if [ "$sstate" = "active" ]; then
                  active_graphical_sid="$sid"
                  break
                fi
              fi
            done < <(loginctl list-sessions --no-legend 2>/dev/null | awk -v u="$current_user" '$3 == u {print $1}' || true)
            session_id="''${active_graphical_sid:-''${graphical_sid:-$fallback_sid}}"
          fi
          if [ -n "$session_id" ]; then
            locked_hint="$(loginctl show-session "$session_id" -p LockedHint --value 2>/dev/null || true)"
            if [ "$locked_hint" = "yes" ]; then
              return 0
            fi
          fi
          return 1
        }
      ''}

      resolve_remote_host() {
        local upstream remote url host
        upstream="$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || true)"
        if [ -n "$upstream" ]; then
          remote="''${upstream%%/*}"
          url="$(git remote get-url "$remote" 2>/dev/null || true)"
          case "$url" in
            http://* | https://* | ssh://* | git://*)
              host="''${url#*://}"
              host="''${host#*@}"
              host="''${host%%/*}"
              host="''${host%%:*}"
              ;;
            *@*:*)
              host="''${url#*@}"
              host="''${host%%:*}"
              ;;
            *)
              host=""
              ;;
          esac
          if [ -n "$host" ]; then
            printf '%s\n' "$host"
            return 0
          fi
        fi
        printf 'github.com\n'
      }

      host_resolvable() {
        local host="$1"
        ${
        if isDarwin
        then ''[[ "$(/usr/bin/dscacheutil -q host -a name "$host" 2>/dev/null || true)" == *"ip_address:"* ]]''
        else ''getent hosts "$host" >/dev/null 2>&1''
      }
      }

      wait_for_network() {
        local target_host attempt
        target_host="$(resolve_remote_host)"
        for attempt in $(seq 1 20); do
          if host_resolvable "$target_host"; then
            return 0
          fi
          if [ "$attempt" -lt 20 ]; then
            sleep 3
          fi
        done
        echo "auto-upgrade: DNS not ready for $target_host after 60s; deferring to next run" >&2
        exit 0
      }
    '';
in {
  auto-upgrade =
    helpers.mkScript
    (
      if isDarwin
      then {
        name = "auto-upgrade";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.git
          pkgs.gnugrep
          pkgs.openssh
          config.nix.package
        ];
        text = ''
          export PATH="/run/current-system/sw/bin:$PATH"

          notify_failure() {
            ${scripts.nixos-notify} -u critical -t 0 -n nix-mascot-panicked "$1" "$2"
          }

          ${networkAndCadenceHelpers}

          LOCK_CHANGED=0
          restore_lock() {
            if [ "$LOCK_CHANGED" -eq 1 ]; then
              git checkout -- flake.lock
            fi
          }

          cadence_skip_if_recent 0

          cd ${flakeDir}

          # Compared against HEAD so a staged edit is caught as well: the lock
          # commit below must only ever contain what nix flake update wrote.
          if ! git diff --quiet HEAD -- flake.lock; then
            notify_failure "Flake Auto-Update Skipped" "flake.lock has uncommitted local changes in ${host.flakePath}."
            exit 1
          fi

          wait_for_network

          OLD_HEAD=$(git rev-parse HEAD)

          # A checkout without an upstream branch has nothing to pull or to push to
          UPSTREAM="$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || true)"
          HAS_UPSTREAM=0
          if [ -n "$UPSTREAM" ]; then
            HAS_UPSTREAM=1
          fi

          if [ "$HAS_UPSTREAM" -eq 1 ]; then
            FETCH_STATUS=0
            fetch_upstream "$UPSTREAM" || FETCH_STATUS=$?
            if [ "$FETCH_STATUS" -eq 75 ] && [ "$IS_SCHEDULED" = "1" ]; then
              echo "auto-upgrade: SSH agent unavailable or unapproved during git fetch; deferring to next run" >&2
              exit 0
            elif [ "$FETCH_STATUS" -ne 0 ]; then
              notify_failure "Flake Auto-Update Failed" "git fetch failed in ${host.flakePath}."
              exit 1
            fi

            # --autostash: local edits to other tracked files must not stall the update
            if ! git rebase --autostash "$UPSTREAM"; then
              notify_failure "Flake Auto-Update Failed" "git rebase failed in ${host.flakePath}."
              exit 1
            fi
          fi

          # A local edit that clashes with the pulled commits is left as a conflict
          # (and kept in git stash); building or committing on top of it is wrong.
          if [ -n "$(git ls-files --unmerged)" ]; then
            notify_failure "Flake Auto-Update Stopped" "Local edits in ${host.flakePath} conflict with the pulled changes. They are kept in git stash."
            exit 1
          fi

          if ! nix flake update; then
            git checkout -- flake.lock
            notify_failure "Flake Auto-Update Failed" "nix flake update failed."
            exit 1
          fi

          if ! git diff --quiet -- flake.lock; then
            LOCK_CHANGED=1
          fi

          PULLED_CHANGES=0
          if [ "$OLD_HEAD" != "$(git rev-parse HEAD)" ]; then
            PULLED_CHANGES=1
          fi

          if [ "$LOCK_CHANGED" -eq 0 ] && [ "$PULLED_CHANGES" -eq 0 ]; then
            mark_success
            exit 0
          fi

          if ! darwin-rebuild build --flake ${lib.escapeShellArg "${host.flakePath}#${systemArgs.hostname}"}; then
            restore_lock
            notify_failure "Flake Auto-Update Failed" "darwin-rebuild build failed for ${systemArgs.hostname}."
            exit 1
          fi

          PUSH_FAILED=0
          if [ "$LOCK_CHANGED" -eq 1 ]; then
            # --only: commit flake.lock alone, never other staged or local edits
            git commit --only -m "nix: auto-update" -- flake.lock
            if [ "$HAS_UPSTREAM" -eq 1 ] && ! git push; then
              PUSH_FAILED=1
            fi
          fi

          mark_success

          BODY="Flake inputs updated successfully and the build succeeded."
          if [ "$PUSH_FAILED" -eq 1 ]; then
            BODY="Flake inputs updated and the build succeeded (git push failed — push manually)."
          fi

          ${scripts.nixos-notify} -e -n nix-mascot-with-packages "Flake Update Available" "$BODY"
        '';
      }
      else let
        osCfg = config.services.configured.auto-upgrade;
        bootHelper = "${osCfg.bootHelper}/bin/auto-upgrade-boot";
        switchHelper = "${osCfg.switchHelper}/bin/auto-upgrade-switch";
        # The flake auto-upgrade-boot.service builds from, without its fragment
        remoteFlake = lib.head (lib.splitString "#" osCfg.flake);
        # Offers to activate the system that was installed for the next boot
        offerSwitch =
          # bash
          ''
            RESPONSE="$(
              ${scripts.nixos-notify} \
                -u critical \
                -t 0 \
                -n nix-mascot-with-packages \
                --action="switch=Switch" \
                "System Update Ready" \
                "$BODY" || true
            )"

            if [[ "$RESPONSE" == *"switch"* ]]; then
              if /run/wrappers/bin/sudo -n ${switchHelper}; then
                ${scripts.nixos-notify} \
                  -n nix-mascot-with-packages \
                  -e \
                  -h string:synchronous:rebuild \
                  "System has been switched" \
                  "The latest configuration is now active"
              else
                notify_failure \
                  "System Switch Failed" \
                  "Failed to activate the new configuration. Check journalctl --user -u auto-upgrade."
                exit 1
              fi
            fi
          '';
      in
        if osCfg.prebuilt
        then {
          name = "auto-upgrade";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.gawk
            pkgs.git
            pkgs.glibc.getent
            pkgs.gnugrep
            pkgs.openssh
            pkgs.procps
            pkgs.systemd
          ];
          # Evaluates and builds nothing: CI updates flake.lock every night,
          # builds main and names the finished system in deploy-<hostname>.
          text = ''
            notify_failure() {
              ${scripts.nixos-notify} -u critical -t 0 -n nix-mascot-panicked "$1" "$2"
            }

            ${networkAndCadenceHelpers}

            # Not now, but the next run in an hour may succeed
            defer() {
              echo "auto-upgrade: $1; deferring to next run" >&2
              if [ "$IS_SCHEDULED" != "1" ]; then
                ${scripts.nixos-notify} -n nix-mascot-with-packages "No System Update Yet" "$1."
              fi
              exit 0
            }

            boot_system() {
              readlink -f -- /nix/var/nix/profiles/system 2>/dev/null || true
            }

            cadence_skip_if_recent 0

            if [ "$IS_SCHEDULED" = "1" ] && session_is_locked; then
              defer "The session is locked"
            fi

            cd ${flakeDir}
            wait_for_network

            UPSTREAM="$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || true)"
            if [[ "$UPSTREAM" != */main ]]; then
              defer "${host.flakePath} does not have main checked out"
            fi

            FETCH_STATUS=0
            fetch_upstream "$UPSTREAM" || FETCH_STATUS=$?
            if [ "$FETCH_STATUS" -eq 75 ]; then
              defer "The SSH agent is unavailable or did not approve git fetch"
            elif [ "$FETCH_STATUS" -ne 0 ]; then
              notify_failure "NixOS Auto-Update Failed" "git fetch failed in ${host.flakePath}."
              exit 1
            fi

            # Only the system of the newest commit: an older one could undo what
            # was installed with rebuild since.
            MAIN="$(git rev-parse "$UPSTREAM")"
            DEPLOY="''${UPSTREAM%/main}/deploy-${systemArgs.hostname}"
            if [ "$(git rev-parse --verify --quiet "$DEPLOY^1" || true)" != "$MAIN" ]; then
              # CI needs minutes to hours. After a day it has failed.
              STALE_FILE="$STATE_DIR/stale"
              MAIN_AGE=$(($(date +%s) - $(git log -1 --format=%ct "$MAIN")))
              if [ "$MAIN_AGE" -gt 86400 ] && [ "$(cat "$STALE_FILE" 2>/dev/null || true)" != "$MAIN" ]; then
                notify_failure \
                  "NixOS Auto-Update Stuck" \
                  "CI has no system of ${systemArgs.hostname} for the newest commit, which is over a day old. Check gh run list."
                mkdir -p -- "$STATE_DIR"
                echo "$MAIN" >"$STALE_FILE"
              fi
              defer "CI has not built the newest commit for ${systemArgs.hostname}"
            fi
            SYSTEM_PATH="$(git show "$DEPLOY:.comin/${systemArgs.hostname}")"

            # Bring the checkout along, or the next rebuild would go back
            if [ "$(git rev-parse HEAD)" != "$MAIN" ]; then
              if ! git merge-base --is-ancestor HEAD "$MAIN"; then
                defer "${host.flakePath} has commits that are not pushed"
              fi
              if ! git merge --ff-only --autostash "$MAIN"; then
                notify_failure "NixOS Auto-Update Failed" "git merge failed in ${host.flakePath}."
                exit 1
              fi
              if [ -n "$(git ls-files --unmerged)" ]; then
                notify_failure \
                  "Local Edits Conflict" \
                  "Local edits in ${host.flakePath} conflict with the pulled changes. They are kept in git stash."
              fi
            fi

            # Each system is installed once, so that a rebuild with local edits
            # stays until there is something new
            INSTALLED_FILE="$STATE_DIR/installed"
            BEFORE="$(boot_system)"
            if [ "$SYSTEM_PATH" = "$BEFORE" ] || [ "$SYSTEM_PATH" = "$(cat "$INSTALLED_FILE" 2>/dev/null || true)" ]; then
              mark_success
              exit 0
            fi

            if ! systemctl --no-ask-password start auto-upgrade-boot.service; then
              notify_failure \
                "NixOS Auto-Update Failed" \
                "Downloading or installing the new system failed. Check journalctl -u auto-upgrade-boot."
              exit 1
            fi
            AFTER="$(boot_system)"
            if [ "$AFTER" = "$BEFORE" ]; then
              defer "main got a new commit just now"
            fi
            mark_success
            echo "$AFTER" >"$INSTALLED_FILE"

            BODY="System downloaded for next boot. Switch now to apply without rebooting."
            ${offerSwitch}
          '';
        }
        else {
          name = "auto-upgrade";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.gawk
            pkgs.git
            pkgs.glibc.getent
            pkgs.gnugrep
            pkgs.jq
            pkgs.openssh
            pkgs.procps
            pkgs.systemd
            config.nix.package
          ];
          text = ''
            TMP_DIR=""
            cleanup() {
              if [ -n "''${TMP_DIR:-}" ]; then
                rm -rf -- "$TMP_DIR"
              fi
            }
            trap cleanup EXIT

            notify_failure() {
              local title="$1"
              local body="$2"
              ${scripts.nixos-notify} \
                -u critical \
                -t 0 \
                -n nix-mascot-panicked \
                "$title" "$body"
            }

            restore_lock() {
              if [ "$LOCK_CHANGED" -eq 1 ]; then
                git checkout -- flake.lock
              fi
            }

            ${networkAndCadenceHelpers}

            LOCK_CHANGED=0
            WAS_PENDING=0
            ${lib.optionalString (osCfg.flake != null) ''
              # Exists while a committed update has not been installed yet, so a
              # later run retries it instead of finding nothing to do
              PENDING_FILE="$STATE_DIR/pending"
              if [ -e "$PENDING_FILE" ]; then
                WAS_PENDING=1
              fi
            ''}
            cadence_skip_if_recent "$WAS_PENDING"

            if [ "$IS_SCHEDULED" = "1" ] && session_is_locked; then
              echo "auto-upgrade: session is locked; deferring to next run" >&2
              exit 0
            fi

            cd ${flakeDir}

            # Compared against HEAD so a staged edit is caught as well: the lock
            # commit below must only ever contain what nix flake update wrote.
            if ! git diff --quiet HEAD -- flake.lock; then
              notify_failure \
                "NixOS Auto-Update Skipped" \
                "flake.lock has uncommitted local changes in ${host.flakePath}."
              exit 1
            fi

            wait_for_network

            OLD_HEAD="$(git rev-parse HEAD)"

            # A checkout without an upstream branch has nothing to pull or to push to
            UPSTREAM="$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || true)"
            HAS_UPSTREAM=0
            if [ -n "$UPSTREAM" ]; then
              HAS_UPSTREAM=1
            fi

            if [ "$HAS_UPSTREAM" -eq 1 ]; then
              FETCH_STATUS=0
              fetch_upstream "$UPSTREAM" || FETCH_STATUS=$?
              if [ "$FETCH_STATUS" -eq 75 ] && [ "$IS_SCHEDULED" = "1" ]; then
                echo "auto-upgrade: SSH agent unavailable or unapproved during git fetch; deferring to next run" >&2
                exit 0
              elif [ "$FETCH_STATUS" -ne 0 ]; then
                notify_failure \
                  "NixOS Auto-Update Failed" \
                  "git fetch failed in ${host.flakePath}."
                exit 1
              fi

              # --autostash: local edits to other tracked files must not stall the update
              if ! git rebase --autostash "$UPSTREAM"; then
                notify_failure \
                  "NixOS Auto-Update Failed" \
                  "git rebase failed in ${host.flakePath}."
                exit 1
              fi
            fi

            # A local edit that clashes with the pulled commits is left as a conflict
            # (and kept in git stash); building or committing on top of it is wrong.
            if [ -n "$(git ls-files --unmerged)" ]; then
              notify_failure \
                "NixOS Auto-Update Stopped" \
                "Local edits in ${host.flakePath} conflict with the pulled changes. They are kept in git stash."
              exit 1
            fi

            if ! nix flake update; then
              git checkout -- flake.lock
              notify_failure \
                "NixOS Auto-Update Failed" \
                "nix flake update failed."
              exit 1
            fi

            if ! git diff --quiet -- flake.lock; then
              LOCK_CHANGED=1
            fi

            PULLED_CHANGES=0
            if [ "$OLD_HEAD" != "$(git rev-parse HEAD)" ]; then
              PULLED_CHANGES=1
            fi

            if [ "$LOCK_CHANGED" -eq 0 ] && [ "$PULLED_CHANGES" -eq 0 ]${lib.optionalString (osCfg.flake != null) " && [ \"$WAS_PENDING\" -eq 0 ]"}; then
              mark_success
              exit 0
            fi

            TMP_DIR="$(mktemp -d)"
            RESULT_LINK="$TMP_DIR/result"

            if ! nix build --out-link "$RESULT_LINK" ${hostFlakeAttr}; then
              restore_lock
              notify_failure \
                "NixOS Auto-Update Build Failed" \
                "Test-build failed for ${systemArgs.hostname}. Check journalctl --user -u auto-upgrade."
              exit 1
            fi

            SYSTEM_PATH="$(readlink -f -- "$RESULT_LINK")"
            CURRENT_BOOT="$(readlink -f -- /nix/var/nix/profiles/system 2>/dev/null || true)"

            if [ "$SYSTEM_PATH" = "$CURRENT_BOOT" ]; then
              if [ "$LOCK_CHANGED" -eq 1 ]; then
                git commit --only -m "nix: auto-update" -- flake.lock
                if [ "$HAS_UPSTREAM" -eq 1 ]; then
                  git push || true
                fi
              fi
              ${lib.optionalString (osCfg.flake != null) ''rm -f -- "$PENDING_FILE"''}
              mark_success
              exit 0
            fi

            ${
              if osCfg.flake != null
              then ''
                # Root builds ${remoteFlake} itself, so the update has to be
                # pushed there first. The test-build above keeps a lock that
                # does not build from ever reaching the remote.
                mkdir -p -- "$(dirname -- "$PENDING_FILE")"
                touch -- "$PENDING_FILE"
                if [ "$LOCK_CHANGED" -eq 1 ]; then
                  git commit --only -m "nix: auto-update" -- flake.lock
                fi

                if [ "$HAS_UPSTREAM" -eq 0 ]; then
                  notify_failure \
                    "NixOS Auto-Update Not Installed" \
                    "${host.flakePath} has no upstream branch, so the update cannot reach ${remoteFlake}. Push it, then run auto-upgrade again."
                  exit 1
                fi

                # A pending lock commit from an earlier run may not be pushed yet
                if [ "$LOCK_CHANGED" -eq 1 ] || [ "$WAS_PENDING" -eq 1 ]; then
                  PUSH_STATUS=0
                  run_git_ssh git push || PUSH_STATUS=$?
                  if [ "$PUSH_STATUS" -eq 75 ] && [ "$IS_SCHEDULED" = "1" ]; then
                    echo "auto-upgrade: SSH agent unavailable or unapproved during git push; deferring to next run" >&2
                    exit 0
                  elif [ "$PUSH_STATUS" -ne 0 ]; then
                    notify_failure \
                      "NixOS Auto-Update Not Installed" \
                      "flake.lock was committed, but git push failed. Push manually, then run auto-upgrade again."
                    exit 1
                  fi
                fi

                # Installing is only right if root will build exactly this commit.
                # GitHub's API caches the head for up to 60 seconds after a push.
                LOCAL_HEAD="$(git rev-parse HEAD)"
                REMOTE_HEAD=""
                for attempt in 1 2 3 4 5; do
                  REMOTE_HEAD="$(nix flake metadata --refresh --json ${lib.escapeShellArg remoteFlake} | jq -r '.locked.rev // empty' || true)"
                  if [ "$REMOTE_HEAD" = "$LOCAL_HEAD" ] || [ "$attempt" -eq 5 ]; then
                    break
                  fi
                  sleep 20
                done

                if [ "$REMOTE_HEAD" != "$LOCAL_HEAD" ]; then
                  notify_failure \
                    "NixOS Auto-Update Not Installed" \
                    "${remoteFlake} is at ''${REMOTE_HEAD:-an unknown commit}, not at local HEAD $LOCAL_HEAD. Push or pull ${host.flakePath}, then run auto-upgrade again."
                  exit 1
                fi

                if ! systemctl --no-ask-password start auto-upgrade-boot.service; then
                  notify_failure \
                    "NixOS Auto-Update Boot Failed" \
                    "Building or installing the pushed configuration failed. Check journalctl -u auto-upgrade-boot."
                  exit 1
                fi
                rm -f -- "$PENDING_FILE"

                BODY="System rebuilt for next boot. Switch now to apply without rebooting."
              ''
              else ''
                if ! /run/wrappers/bin/sudo -n ${bootHelper} "$SYSTEM_PATH"; then
                  restore_lock
                  notify_failure \
                    "NixOS Auto-Update Boot Failed" \
                    "Test-build passed, but installing the boot generation failed. Check journalctl --user -u auto-upgrade."
                  exit 1
                fi

                PUSH_FAILED=0
                if [ "$LOCK_CHANGED" -eq 1 ]; then
                  git commit --only -m "nix: auto-update" -- flake.lock
                  if [ "$HAS_UPSTREAM" -eq 1 ] && ! git push; then
                    PUSH_FAILED=1
                  fi
                fi

                BODY="System rebuilt for next boot. Switch now to apply without rebooting."
                if [ "$PUSH_FAILED" -eq 1 ]; then
                  BODY="System rebuilt for next boot (git push failed — push manually). Switch now to apply without rebooting."
                fi
              ''
            }

            mark_success

            ${offerSwitch}
          '';
        }
    );
}

{
  config,
  lib,
  pkgs,
  ...
}: let
  livesyncMarker = lib.escapeShellArg config.configured.server.services.livesync-cli.markerFile;

  gcpLogEvent = pkgs.writeShellScriptBin "gcp-log-event" ''
    set -euo pipefail

    severity="''${1:?severity required (NOTICE|WARNING|ERROR|CRITICAL)}"
    event="''${2:?event type required}"
    summary="''${3:?summary required}"
    details_json="''${4:-"{}"}"

    meta="http://metadata.google.internal/computeMetadata/v1"
    token=$(${pkgs.curl}/bin/curl -fsS --max-time 10 -H "Metadata-Flavor: Google" \
      "$meta/instance/service-accounts/default/token" | ${pkgs.jq}/bin/jq -r .access_token)
    if [ -z "$token" ] || [ "$token" = "null" ]; then
      echo "gcp-log-event: failed to acquire GCE metadata OAuth token" >&2
      exit 1
    fi
    project_id=$(${pkgs.curl}/bin/curl -fsS --max-time 10 -H "Metadata-Flavor: Google" \
      "$meta/project/project-id")
    instance_id=$(${pkgs.curl}/bin/curl -fsS --max-time 10 -H "Metadata-Flavor: Google" \
      "$meta/instance/id")
    zone_full=$(${pkgs.curl}/bin/curl -fsS --max-time 10 -H "Metadata-Flavor: Google" \
      "$meta/instance/zone")
    zone="''${zone_full##*/}"

    payload=$(${pkgs.jq}/bin/jq -n \
      --arg project "$project_id" \
      --arg instance "$instance_id" \
      --arg zone "$zone" \
      --arg severity "$severity" \
      --arg event "$event" \
      --arg host "${config.networking.hostName}" \
      --arg summary "$summary" \
      --argjson details "$details_json" \
      '{
        logName: ("projects/" + $project + "/logs/brainix-alerts"),
        resource: {
          type: "gce_instance",
          labels: {
            project_id: $project,
            instance_id: $instance,
            zone: $zone
          }
        },
        entries: [
          {
            severity: $severity,
            jsonPayload: {
              event: $event,
              host: $host,
              summary: $summary,
              details: $details
            }
          }
        ]
      }')

    ${pkgs.util-linux}/bin/logger -t brainix-alert "[$severity] $event: $summary"

    printf '%s' "$payload" \
      | ${pkgs.curl}/bin/curl -fsS --max-time 15 --retry 2 -X POST \
        -H @<(printf 'Authorization: Bearer %s\n' "$token") \
        -H "Content-Type: application/json" \
        --data-binary @- \
        "https://logging.googleapis.com/v2/entries:write" >/dev/null
  '';

  unitFailedScript = pkgs.writeShellScript "gcp-alert-unit-failed" ''
    set -euo pipefail
    unit="''${1:?unit name required}"
    result=$(${pkgs.systemd}/bin/systemctl show "$unit" -p Result --value 2>/dev/null || echo "unknown")
    exit_code=$(${pkgs.systemd}/bin/systemctl show "$unit" -p ExecMainStatus --value 2>/dev/null || echo "unknown")
    logs=$(${pkgs.systemd}/bin/journalctl -u "$unit" -n 15 --no-pager --output=short-iso 2>/dev/null || true)

    details=$(${pkgs.jq}/bin/jq -n \
      --arg unit "$unit" \
      --arg result "$result" \
      --arg exit_code "$exit_code" \
      --arg logs "$logs" \
      '{ unit: $unit, result: $result, exit_code: $exit_code, recent_logs: $logs }')

    exec ${gcpLogEvent}/bin/gcp-log-event ERROR service_unhealthy \
      "Systemd unit $unit failed (result=$result, exit=$exit_code)" \
      "$details"
  '';

  healthCheckScript = pkgs.writeShellScript "brainix-health-check" ''
    set -euo pipefail

    state_dir="/run/brainix-alerts"
    mkdir -p "$state_dir"
    unhealthy_file="$state_dir/unhealthy_units"
    comin_file="$state_dir/last_comin_error"
    touch "$unhealthy_file" "$comin_file"

    declare -A current_issues=()

    # 1. Any failed systemd units
    while IFS= read -r unit; do
      [ -n "$unit" ] || continue
      current_issues["$unit"]="failed"
    done < <(${pkgs.systemd}/bin/systemctl --failed --no-legend --plain | ${pkgs.gawk}/bin/awk '{print $1}')

    # 2. Units stuck in an auto-restart / crash-loop (NRestarts >= 2 while activating)
    while IFS= read -r unit; do
      [ -n "$unit" ] || continue
      restarts=$(${pkgs.systemd}/bin/systemctl show "$unit" -p NRestarts --value 2>/dev/null || echo "0")
      if [ "''${restarts:-0}" -ge 2 ] 2>/dev/null; then
        current_issues["$unit"]="crash-looping (restarts=$restarts)"
      fi
    done < <(${pkgs.systemd}/bin/systemctl list-units --state=activating --no-legend --plain | ${pkgs.gawk}/bin/awk '{print $1}')

    # 3. Core services that must stay active (skip during active comin switches)
    comin_json=$(${config.services.comin.package}/bin/comin status --json 2>/dev/null || true)
    comin_deploying=$(printf '%s' "$comin_json" | ${pkgs.jq}/bin/jq -r '.deployer.is_deploying // false' 2>/dev/null || echo "false")

    if [ "$comin_deploying" != "true" ]; then
      required_units=(
        nginx.service
        comin.service
        fail2ban.service
        sshd.service
        container@nb-gitlab.service
        nb-gitlab-ssh-proxy.service
        ${lib.optionalString (config.configured.server.services.netbird-gitlab.authHelper.enable or false) "nb-gitlab-auth-helper.service"}
        hey-computer.service
        hey-computer-messenger-bridge.service
        hc-sandbox-runner.service
        ${lib.optionalString (config.configured.geminiKeyProxy.enable or false) "gemini-key-proxy.service"}
        ${lib.optionalString (config.services.hey-computer.headlessKeyring.enable or false) "hey-computer-keyring.service"}
      )
      # Skipped by systemd until the vault has been set up
      if [ -e ${livesyncMarker} ]; then
        required_units+=(livesync-cli.service)
      fi
      for unit in "''${required_units[@]}"; do
        state=$(${pkgs.systemd}/bin/systemctl is-active "$unit" 2>/dev/null || true)
        if [ "$state" != "active" ] && [ "$state" != "reloading" ]; then
          if [ "$state" = "activating" ]; then
            restarts=$(${pkgs.systemd}/bin/systemctl show "$unit" -p NRestarts --value 2>/dev/null || echo "0")
            if [ "''${restarts:-0}" -lt 2 ] 2>/dev/null; then
              continue
            fi
          fi
          current_issues["$unit"]="state=$state"
        fi
      done
    fi

    # The vault sync stays active while it cannot reach the server, both before
    # its daemon starts and later. The daemon backs off to five minutes, so the
    # last message is recent enough.
    sync_state=$(${pkgs.systemd}/bin/journalctl -u livesync-cli.service --since -20min --no-pager --output=cat 2>/dev/null \
      | ${pkgs.gnugrep}/bin/grep -oE '(Poll error|Server not reachable) \([0-9]+ consecutive\)|Replication recovered|Initial replication complete' | ${pkgs.coreutils}/bin/tail -n 1 || true)
    if [[ "$sync_state" =~ \(([0-9]+) ]] && [ "''${BASH_REMATCH[1]}" -ge 5 ]; then
      current_issues["livesync-cli.service"]="not syncing (''${BASH_REMATCH[1]} failed attempts)"
    fi

    # Emit alerts for newly unhealthy units (deduped while issue persists)
    for unit in "''${!current_issues[@]}"; do
      reason="''${current_issues[$unit]}"
      if ! ${pkgs.gnugrep}/bin/grep -Fxq "$unit" "$unhealthy_file"; then
        logs=$(${pkgs.systemd}/bin/journalctl -u "$unit" -n 15 --no-pager --output=short-iso 2>/dev/null || true)
        details=$(${pkgs.jq}/bin/jq -n \
          --arg unit "$unit" \
          --arg reason "$reason" \
          --arg logs "$logs" \
          '{ unit: $unit, reason: $reason, recent_logs: $logs }')
        ${gcpLogEvent}/bin/gcp-log-event ERROR service_unhealthy \
          "Service $unit is unhealthy ($reason)" \
          "$details" || true
      fi
    done

    # Emit recovery notice for previously unhealthy units that are now healthy
    while IFS= read -r prev_unit; do
      [ -n "$prev_unit" ] || continue
      if [ -z "''${current_issues[$prev_unit]+x}" ]; then
        details=$(${pkgs.jq}/bin/jq -n --arg unit "$prev_unit" '{ unit: $unit }')
        ${gcpLogEvent}/bin/gcp-log-event NOTICE service_recovered \
          "Service $prev_unit recovered" \
          "$details" || true
      fi
    done < "$unhealthy_file"

    # Persist current unhealthy list
    : > "$unhealthy_file"
    for unit in "''${!current_issues[@]}"; do
      printf '%s\n' "$unit" >> "$unhealthy_file"
    done

    # 4. Check comin eval/build/deploy/fetch errors via comin status --json
    if [ -n "$comin_json" ]; then
      comin_sig=""
      comin_summary=""
      comin_details="{}"

      eval_err=$(printf '%s' "$comin_json" | ${pkgs.jq}/bin/jq -r '.builder.generation.eval_err // ""')
      build_err=$(printf '%s' "$comin_json" | ${pkgs.jq}/bin/jq -r '.builder.generation.build_err // ""')
      deploy_status=$(printf '%s' "$comin_json" | ${pkgs.jq}/bin/jq -r '.deployer.deployment.status // ""')
      deploy_err=$(printf '%s' "$comin_json" | ${pkgs.jq}/bin/jq -r '.deployer.deployment.error_msg // ""')
      fetch_err=$(printf '%s' "$comin_json" | ${pkgs.jq}/bin/jq -r '[.fetcher.git_repository_status.remotes[]?.fetch_error_msg // empty | select(. != "")] | join("; ")')
      comin_busy=$(printf '%s' "$comin_json" | ${pkgs.jq}/bin/jq -r '
        (.builder.is_evaluating // false)
        or (.builder.is_building // false)
        or (.deployer.is_deploying // false)
      ' 2>/dev/null || echo "false")

      if [ -n "$eval_err" ]; then
        gen_uuid=$(printf '%s' "$comin_json" | ${pkgs.jq}/bin/jq -r '.builder.generation.uuid // "unknown"')
        sha=$(printf '%s' "$comin_json" | ${pkgs.jq}/bin/jq -r '.builder.generation.source.git.selected_commit_id // "unknown"')
        comin_sig="eval:$gen_uuid"
        comin_summary="comin evaluation failed on commit ''${sha:0:8}"
        comin_details=$(${pkgs.jq}/bin/jq -n --arg phase "eval" --arg sha "$sha" --arg uuid "$gen_uuid" --arg err "$eval_err" \
          '{ phase: $phase, commit: $sha, generation: $uuid, error: $err }')
      elif [ -n "$build_err" ]; then
        gen_uuid=$(printf '%s' "$comin_json" | ${pkgs.jq}/bin/jq -r '.builder.generation.uuid // "unknown"')
        sha=$(printf '%s' "$comin_json" | ${pkgs.jq}/bin/jq -r '.builder.generation.source.git.selected_commit_id // "unknown"')
        comin_sig="build:$gen_uuid"
        comin_summary="comin build failed on commit ''${sha:0:8}"
        comin_details=$(${pkgs.jq}/bin/jq -n --arg phase "build" --arg sha "$sha" --arg uuid "$gen_uuid" --arg err "$build_err" \
          '{ phase: $phase, commit: $sha, generation: $uuid, error: $err }')
      elif [ "$deploy_status" = "failed" ] || [ -n "$deploy_err" ]; then
        dep_uuid=$(printf '%s' "$comin_json" | ${pkgs.jq}/bin/jq -r '.deployer.deployment.uuid // "unknown"')
        sha=$(printf '%s' "$comin_json" | ${pkgs.jq}/bin/jq -r '.deployer.deployment.generation.source.git.selected_commit_id // "unknown"')
        comin_sig="deploy:$dep_uuid"
        comin_summary="comin deployment failed on commit ''${sha:0:8}"
        comin_details=$(${pkgs.jq}/bin/jq -n --arg phase "deploy" --arg status "$deploy_status" --arg sha "$sha" --arg uuid "$dep_uuid" --arg err "$deploy_err" \
          '{ phase: $phase, status: $status, commit: $sha, deployment: $uuid, error: $err }')
      elif [ -n "$fetch_err" ]; then
        comin_sig="fetch:$fetch_err"
        comin_summary="comin git fetch failed"
        comin_details=$(${pkgs.jq}/bin/jq -n --arg phase "fetch" --arg err "$fetch_err" \
          '{ phase: $phase, error: $err }')
      fi

      prev_sig=$(cat "$comin_file")
      if [ -n "$comin_sig" ] && [ "$comin_sig" != "$prev_sig" ]; then
        ${gcpLogEvent}/bin/gcp-log-event ERROR comin_failed "$comin_summary" "$comin_details" || true
        printf '%s' "$comin_sig" > "$comin_file"
      elif [ -z "$comin_sig" ] && [ -n "$prev_sig" ] && [ "$comin_busy" != "true" ]; then
        ${gcpLogEvent}/bin/gcp-log-event NOTICE comin_recovered "comin recovered from previous failure ($prev_sig)" '{}' || true
        : > "$comin_file"
      fi
    fi
  '';

  bootRollbackCheckScript = pkgs.writeShellScript "boot-rollback-check" ''
    set -euo pipefail

    shopt -s nullglob
    failed_entries=()
    for f in /boot/loader/entries/*+0.conf /boot/loader/entries/*+0-*.conf; do
      failed_entries+=("$(basename "$f")")
    done
    shopt -u nullglob

    booted=$(readlink -f /run/booted-system)
    booted_kernel=$(readlink -f /run/booted-system/kernel)
    comin_profile=""
    comin_kernel=""
    if [ -L /nix/var/nix/profiles/system-profiles/comin ]; then
      comin_profile=$(readlink -f /nix/var/nix/profiles/system-profiles/comin)
      comin_kernel=$(readlink -f "$comin_profile/kernel" 2>/dev/null || true)
    fi

    uptime_secs=$(${pkgs.gawk}/bin/awk '{printf "%d", $1}' /proc/uptime)
    mismatch=false
    if [ "$uptime_secs" -lt 300 ] && [ -n "$comin_profile" ] && [ "$booted" != "$comin_profile" ]; then
      mismatch=true
    fi

    if [ "''${#failed_entries[@]}" -gt 0 ] || [ "$mismatch" = "true" ]; then
      entries_json=$(printf '%s\n' "''${failed_entries[@]}" | ${pkgs.jq}/bin/jq -R . | ${pkgs.jq}/bin/jq -s .)
      details=$(${pkgs.jq}/bin/jq -n \
        --arg booted "$booted" \
        --arg booted_kernel "$booted_kernel" \
        --arg expected "$comin_profile" \
        --arg expected_kernel "$comin_kernel" \
        --argjson uptime_secs "$uptime_secs" \
        --argjson mismatch "$mismatch" \
        --argjson failed_entries "$entries_json" \
        '{
          booted_system: $booted,
          booted_kernel: $booted_kernel,
          expected_comin_system: $expected,
          expected_comin_kernel: $expected_kernel,
          uptime_secs: $uptime_secs,
          booted_differs_from_comin: $mismatch,
          exhausted_boot_entries: $failed_entries
        }')

      exec ${gcpLogEvent}/bin/gcp-log-event CRITICAL boot_rollback \
        "brainix booted into an unexpected or rolled-back generation (mismatch=$mismatch, exhausted_entries=''${#failed_entries[@]})" \
        "$details"
    fi

    echo "Boot verification OK (uptime=''${uptime_secs}s): no rollback or exhausted (+0) boot entries."
  '';
in {
  environment.systemPackages = [gcpLogEvent];

  systemd.services = {
    "gcp-alert-unit-failed@" = {
      description = "Report failed systemd unit %i to GCP Cloud Logging";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${unitFailedScript} %i";
      };
    };

    auto-reboot-if-needed.onFailure = ["gcp-alert-unit-failed@%n.service"];
    nix-optimise.onFailure = ["gcp-alert-unit-failed@%n.service"];
    boot-health-check.onFailure = ["gcp-alert-unit-failed@%n.service"];

    brainix-health-check = {
      description = "Check systemd services and comin status and report issues to GCP Cloud Logging";
      after = ["network-online.target"];
      wants = ["network-online.target"];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = healthCheckScript;
      };
    };

    boot-rollback-check = {
      description = "Detect failed boot-counting entries or rollback to a previous NixOS generation";
      after = ["network-online.target" "systemd-bless-boot.service"];
      wants = ["network-online.target"];
      wantedBy = ["multi-user.target"];
      restartIfChanged = false;
      stopIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = bootRollbackCheckScript;
      };
    };
  };

  systemd.timers.brainix-health-check = {
    description = "Periodic health check for brainix services and comin";
    wantedBy = ["timers.target"];
    timerConfig = {
      OnBootSec = "2min";
      OnUnitActiveSec = "2min";
      AccuracySec = "15s";
    };
  };
}

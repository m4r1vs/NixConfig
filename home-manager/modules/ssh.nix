{
  host,
  lib,
  config,
  ...
}:
with lib; let
  cfg = config.programs.configured.ssh;
  remarkableCfg = config.programs.configured.remarkable;
  inherit (host) isDarwin isDev;
  # Own machines that announce themselves via mDNS/Bonjour (configured.mdns
  # on NixOS, networking.localHostName on darwin).
  lanHosts = ["worknix" "nixpad" "desknix" "nixbook" "winix"];
in {
  options.programs.configured.ssh = {
    enable = mkEnableOption "Secure Shell";
  };
  config = mkIf cfg.enable {
    programs.ssh = {
      enable = true;
      enableDefaultConfig = false;
      settings = {
        # `ssh worknix` -> worknix.local, resolved on whatever LAN we're on.
        "Host ${concatStringsSep " " lanHosts}" = mkIf isDev (hm.dag.entryBefore ["Host *"] {
          HostName = "%h.local";
        });
        # `ssh nixner` -> GCP server at nixner.niveri.dev.
        "Host nixner" = mkIf isDev (hm.dag.entryBefore ["Host *"] {
          HostName = "nixner.niveri.dev";
          User = "mn";
        });
        # `ssh brainix` -> dedicated hey-computer GCP server via IAP tunnel (no public TCP 22).
        "Host brainix" = mkIf isDev (hm.dag.entryBefore ["Host *"] {
          HostName = "brainix";
          User = "mn";
          ProxyCommand = "gcloud compute start-iap-tunnel brainix %p --listen-on-stdin --project=nixner --zone=europe-west1-b --quiet";
        });
        # `ssh windows` / `ssh windows.local` -> native Windows OpenSSH (PowerShell 7)
        # on winix port 2222 (WSL sshd owns port 22).
        "Host windows windows.local" = mkIf isDev (hm.dag.entryBefore ["Host *"] {
          HostName = "winix.local";
          Port = 2222;
          User = "mariu";
        });
        # `ssh remarkable-usb` -> reMarkable tablet over USB-C network interface.
        "Host remarkable-usb" = mkIf (remarkableCfg.enable && remarkableCfg.sshUsbHost != "") (hm.dag.entryBefore ["Host *"] {
          HostName = remarkableCfg.sshUsbHost;
          User = "root";
          ConnectTimeout = 3;
        });
        # `ssh remarkable` / `ssh remarkable-wifi` -> reMarkable tablet over Wi-Fi.
        "Host remarkable remarkable-wifi" = mkIf (remarkableCfg.enable && remarkableCfg.sshWifiHost != "") (hm.dag.entryBefore ["Host *"] {
          HostName = remarkableCfg.sshWifiHost;
          User = "root";
        });
        "Host *" = {
          forwardAgent = false;
          addKeysToAgent = "no";
          compression = false;
          serverAliveInterval = 0;
          serverAliveCountMax = 3;
          hashKnownHosts = false;
          userKnownHostsFile = "~/.ssh/known_hosts";
          controlMaster = "no";
          controlPath = "~/.ssh/master-%r@%n:%p";
          controlPersist = "no";
          # OpenSSH 10.1+ defaults to `IPQoS ef cs0` (DSCP EF -> WMM AC_VO / TID 6),
          # which stalls on MT7922 when TID 6 desyncs on 5 GHz Wi-Fi.
          IPQoS = "none";
          IdentityAgent =
            if isDarwin
            then "\"~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock\""
            else "\"~/.1password/agent.sock\"";
        };
      };
    };
  };
}
